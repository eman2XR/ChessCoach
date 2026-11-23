// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "CoachCore",
    platforms: [.macOS(.v15), .visionOS(.v26)],
    products: [
        .library(name: "ChessKit", targets: ["ChessKit"]),
        .library(name: "CoachCore", targets: ["CoachCore"]),
    ],
    targets: [
        .target(name: "ChessKit"),
        .target(
            name: "CoachCore",
            dependencies: ["ChessKit"],
            resources: [
                .copy("Resources/Openings"),
                .copy("Resources/Knowledge"),
            ]
        ),
        .executableTarget(
            name: "OpeningIndexTool",
            dependencies: ["CoachCore"]
        ),
        .executableTarget(
            name: "CoachLab",
            dependencies: ["CoachCore", "ChessKit"]
        ),
        .testTarget(
            name: "CoachCoreTests",
            dependencies: ["CoachCore", "ChessKit"]
        ),
    ]
)
