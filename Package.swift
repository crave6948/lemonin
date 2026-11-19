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
            targets: ["LemoninApp"]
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
        .executableTarget(
            name: "LemoninApp",
            dependencies: ["LemoninCore"],
            path: "Sources/LemoninApp"
        ),
        .executableTarget(
            name: "LemoninTestRunner",
            dependencies: ["LemoninCore"],
            path: "Tests/LemoninTests"
        )
    ]
)
