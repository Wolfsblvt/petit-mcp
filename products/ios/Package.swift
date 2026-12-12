// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PlanetCompanion",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "PlanetCore", targets: ["PlanetCore"])],
    targets: [
        .target(name: "PlanetCore"),
        .testTarget(name: "PlanetCoreTests", dependencies: ["PlanetCore"], resources: [.copy("Fixtures")])
    ]
)
