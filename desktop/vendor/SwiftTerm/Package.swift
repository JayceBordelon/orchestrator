// swift-tools-version:5.9
// Vendored, see ../README.md. Only the library, with our patches applied.
import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [
        .target(
            name: "SwiftTerm", path: "Sources/SwiftTerm", exclude: ["Mac/README.md"],
            resources: [.process("Apple/Metal/Shaders.metal")])
    ]
)
