// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DriveIgnore",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "DriveIgnore", targets: ["DriveIgnore"])
    ],
    targets: [
        // Core logic: the ignore flag, repository scanning, protection modes, Drive account detection.
        .target(
            name: "DriveIgnoreCore",
            path: "Sources/DriveIgnoreCore"
        ),
        // Menu bar app (SwiftUI + AppKit glue).
        .executableTarget(
            name: "DriveIgnore",
            dependencies: ["DriveIgnoreCore"],
            path: "Sources/DriveIgnore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DriveIgnoreCoreTests",
            dependencies: ["DriveIgnoreCore"],
            path: "Tests/DriveIgnoreCoreTests"
        )
    ]
)
