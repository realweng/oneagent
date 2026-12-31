// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OneAgent",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "OneAgentCore", targets: ["OneAgentCore"]),
    ],
    targets: [
        .target(
            name: "OneAgentCore",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(
            name: "OneAgentCoreTests",
            dependencies: ["OneAgentCore"]
        ),
    ]
)
