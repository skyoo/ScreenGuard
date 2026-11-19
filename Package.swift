// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ScreenGuard",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "ScreenGuard", targets: ["ScreenGuard"])
    ],
    targets: [
        .executableTarget(
            name: "ScreenGuard",
            path: "Sources/ScreenGuard"
        ),
        .testTarget(
            name: "ScreenGuardTests",
            dependencies: ["ScreenGuard"],
            path: "Tests/ScreenGuardTests"
        )
    ]
)
