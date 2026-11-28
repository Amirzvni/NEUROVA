// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NeurovaKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NeurovaDomain", targets: ["NeurovaDomain"]),
        .library(name: "NeurovaStore", targets: ["NeurovaStore"]),
        .library(name: "ClaudeEngine", targets: ["ClaudeEngine"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0"),
    ],
    targets: [
        .target(name: "NeurovaDomain"),
        .target(
            name: "NeurovaStore",
            dependencies: ["NeurovaDomain", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(name: "ClaudeEngine"),
        .testTarget(name: "NeurovaDomainTests", dependencies: ["NeurovaDomain"]),
        .testTarget(name: "NeurovaStoreTests", dependencies: ["NeurovaStore"]),
        .testTarget(name: "ClaudeEngineTests", dependencies: ["ClaudeEngine"]),
    ],
    swiftLanguageModes: [.v6]
)
