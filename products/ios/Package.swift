// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "PlanetCompanion",
    defaultLocalization: "en",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "PlanetCore", targets: ["PlanetCore"]),
        .library(name: "PlanetTools", targets: ["PlanetTools"])
    ],
    dependencies: [
        // Swift MCP SDK 0.12.1. Its manifest also uses a branch dependency.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", revision: "a0ae212ebf6eab5f754c3129608bc5557637e605")
    ],
    targets: [
        .target(name: "PlanetCore", resources: [
            .copy("game-guide-topics.json"), .copy("rebella-stones-guide.json"), .copy("mining-spots-guide.json"),
            .copy("neighbor-offers-guide.json"), .copy("msafiri-expedition-guide.json"), .copy("tree-inspo-guide.json"),
            .copy("first-day-cooking-guide.json"), .copy("friend-gift-guide.json"), .copy("gift-hints.json"),
            .copy("launch-rewards.json"), .copy("event-activities.json"), .copy("meteorite-terraforming-guide.json"),
            .process("Resources"),
        ]),
        .target(name: "PlanetTools", dependencies: ["PlanetCore", .product(name: "MCP", package: "swift-sdk")],
                resources: [.process("Resources")]),
        .testTarget(name: "PlanetCoreTests", dependencies: ["PlanetCore", "PlanetTools"], resources: [.copy("Fixtures")])
    ]
)
