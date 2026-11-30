// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "build-desktop",
    platforms: [.macOS(.v14)],
    dependencies: [
        // 1.18.0 with patches, see vendor/README.md. 1.19 and later need a
        // newer Swift than Xcode 16.3 ships.
        .package(path: "vendor/SwiftTerm"),
    ],
    targets: [
        .target(name: "BuildCore"),
        .target(
            name: "BuildUI",
            dependencies: ["BuildCore", .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .executableTarget(name: "BuildDesktop", dependencies: ["BuildUI", "BuildCore"]),
        .testTarget(name: "BuildCoreTests", dependencies: ["BuildCore"]),
        .testTarget(name: "BuildUITests", dependencies: ["BuildUI", "BuildCore"]),
    ]
)
