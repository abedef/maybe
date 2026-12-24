// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Perhaps",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LedgerCore", targets: ["LedgerCore"]),
        .executable(name: "Perhaps", targets: ["Perhaps"]),
    ],
    dependencies: [
        // Before 1.0, a new minor version may break its interface.
        .package(url: "https://github.com/anthropics/ClaudeForFoundationModels.git", .upToNextMinor(from: "0.2.4")),
    ],
    targets: [
        .target(name: "LedgerCore"),
        .executableTarget(name: "Perhaps", dependencies: ["LedgerCore", "ClaudeForFoundationModels"]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"]),
        .testTarget(name: "PerhapsTests", dependencies: ["Perhaps", "LedgerCore", "ClaudeForFoundationModels"]),
    ]
)
