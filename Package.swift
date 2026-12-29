// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "GateOpener",
    platforms: [
        .macOS(.v14),
        .iOS(.v18),
        .watchOS(.v11)
    ],
    products: [
        .executable(name: "GateOpener", targets: ["GateOpener"]),
        .library(name: "GateOpenerCore", targets: ["GateOpenerCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/TelemetryDeck/SwiftSDK", from: "2.14.3")
    ],
    targets: [
        .executableTarget(
            name: "GateOpener",
            dependencies: [
                "GateOpenerCore",
                .product(name: "TelemetryDeck", package: "SwiftSDK")
            ]
        ),
        .target(
            name: "GateOpenerCore"
        ),
        .testTarget(
            name: "GateOpenerCoreTests",
            dependencies: ["GateOpenerCore"],
            resources: [.process("Fixtures")]
        )
    ]
)
