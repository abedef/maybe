// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Perhaps",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LedgerCore", targets: ["LedgerCore"]),
        .executable(name: "Perhaps", targets: ["Perhaps"]),
    ],
    targets: [
        .target(name: "LedgerCore"),
        .executableTarget(name: "Perhaps", dependencies: ["LedgerCore"]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"]),
    ]
)
