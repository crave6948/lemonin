// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "lemonin",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "lemonin",
            targets: ["LemoninLauncher"]
        ),
        .executable(
            name: "LemoninTestRunner",
            targets: ["LemoninTestRunner"]
        )
    ],
    dependencies: [],
    targets: [
        .target(
            name: "LemoninCore",
            path: "Sources/LemoninCore"
        ),
        .target(
            name: "LemoninApp",
            dependencies: ["LemoninCore"],
            path: "Sources/LemoninApp"
        ),
        .executableTarget(
            name: "LemoninLauncher",
            dependencies: ["LemoninApp", "LemoninCore"],
            path: "Sources/LemoninLauncher"
        ),
        .executableTarget(
            name: "LemoninTestRunner",
            dependencies: ["LemoninCore", "LemoninApp"],
            path: "Tests/LemoninTests"
        )
    ]
)
