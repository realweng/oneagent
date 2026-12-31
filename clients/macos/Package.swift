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
        .executable(name: "OneAgentApp", targets: ["OneAgentApp"]),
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
        .executableTarget(
            name: "OneAgentApp",
            dependencies: ["OneAgentCore"]
        ),
        .testTarget(
            name: "OneAgentTests",
            dependencies: ["OneAgentCore"]
        ),
    ]
)
