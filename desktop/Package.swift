// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "orchestrator-desktop",
    platforms: [.macOS(.v14)],
    dependencies: [
        // 1.18.0 with patches, see vendor/README.md. 1.19 and later need a
        // newer Swift than Xcode 16.3 ships.
        .package(path: "vendor/SwiftTerm"),
    ],
    targets: [
        .target(name: "OrchestratorCore"),
        .target(
            name: "OrchestratorUI",
            dependencies: ["OrchestratorCore", .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .executableTarget(name: "OrchestratorDesktop", dependencies: ["OrchestratorUI", "OrchestratorCore"]),
        // What every test of the editor stage tells its story with.
        .target(name: "OrchestratorTestSupport", path: "Tests/Support"),
        .testTarget(name: "OrchestratorCoreTests", dependencies: ["OrchestratorCore", "OrchestratorTestSupport"]),
        .testTarget(name: "OrchestratorUITests", dependencies: ["OrchestratorUI", "OrchestratorCore", "OrchestratorTestSupport"]),
    ]
)
