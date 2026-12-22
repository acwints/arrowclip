// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Arrowclip",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "ArrowclipCore", path: "Sources/ArrowclipCore"),
        .executableTarget(name: "Arrowclip", dependencies: ["ArrowclipCore"], path: "Sources/Arrowclip"),
        .testTarget(name: "ArrowclipCoreTests", dependencies: ["ArrowclipCore"], path: "Tests/ArrowclipCoreTests"),
        .testTarget(name: "ArrowclipTests", dependencies: ["Arrowclip"], path: "Tests/ArrowclipTests"),
    ]
)
