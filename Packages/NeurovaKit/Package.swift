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
        .library(name: "NeurovaImport", targets: ["NeurovaImport"]),
        .library(name: "Cortana", targets: ["Cortana"]),
        .library(name: "NeurovaReader", targets: ["NeurovaReader"]),
        .library(name: "NeurovaLearning", targets: ["NeurovaLearning"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0"),
    ],
    targets: [
        .target(name: "NeurovaDomain"),
        .target(
            name: "NeurovaStore",
            dependencies: ["NeurovaDomain", "NeurovaLearning", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(name: "ClaudeEngine"),
        .target(name: "NeurovaImport", dependencies: ["NeurovaDomain"]),
        .target(name: "NeurovaReader", dependencies: ["NeurovaDomain", "NeurovaLearning"]),
        .target(name: "NeurovaLearning", dependencies: ["NeurovaDomain"]),
        .target(name: "Cortana", dependencies: ["NeurovaDomain", "NeurovaStore", "NeurovaImport", "ClaudeEngine", "NeurovaLearning", .product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "NeurovaLearningTests", dependencies: ["NeurovaLearning"]),
        .testTarget(name: "NeurovaDomainTests", dependencies: ["NeurovaDomain"]),
        .testTarget(name: "NeurovaStoreTests", dependencies: ["NeurovaStore"]),
        .testTarget(name: "ClaudeEngineTests", dependencies: ["ClaudeEngine"]),
        .testTarget(name: "NeurovaReaderTests", dependencies: ["NeurovaReader", "NeurovaLearning"]),
        .testTarget(name: "NeurovaImportTests", dependencies: ["NeurovaImport"]),
        .testTarget(name: "CortanaTests", dependencies: ["Cortana", "NeurovaStore", "NeurovaImport", "NeurovaReader", "ClaudeEngine", .product(name: "GRDB", package: "GRDB.swift")]),
    ],
    swiftLanguageModes: [.v6]
)
