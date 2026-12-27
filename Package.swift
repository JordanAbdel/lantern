// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HubCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "HubCore", targets: ["HubCore"]),
        .executable(name: "hubd", targets: ["hubd"]),
        .executable(name: "hub", targets: ["HubCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.5.0"),
    ],
    targets: [
        .target(name: "HubCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .executableTarget(name: "hubd", dependencies: ["HubCore"]),
        // Not named "hub": the disk is case-insensitive, so it would collide with the Hub app.
        .executableTarget(name: "HubCLI", dependencies: ["HubCore"]),
        .executableTarget(name: "HubBench", dependencies: ["HubCore"]),
        .testTarget(name: "Acceptance", dependencies: ["HubCore", "hubd", "HubCLI"], path: "Acceptance"),
    ]
)
